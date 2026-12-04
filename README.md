# phone-list-normalizer

Normalizza in formato **E.164** i numeri di telefono di una lista importata
(CSV esportati da gestionali, rubriche, form web), dove lo stesso numero
arriva scritto in dieci modi diversi.

Ruby, nessuna dipendenza esterna: solo stdlib e minitest.

## Il problema

La normalizzazione in sé è facile. La parte che rompe le cose in produzione è
un'altra: **cosa fai con i valori che non sono numeri validi.** La scorciatoia
è saltarli e importare il resto, e funziona finché qualcuno non chiede perché
200 persone non hanno ricevuto la comunicazione. A quel punto il file originale
non c'è più e non sai nemmeno quali numeri erano.

Qui l'idea è l'opposto: **niente viene scartato in silenzio.** Ogni valore che
non diventa un numero valido finisce nel report degli scarti con il valore
originale e il motivo, in modo che sia correggibile a monte. I totali del
riepilogo quadrano sempre con gli input letti (`accettati + duplicati +
scartati == letti`), ed è una proprietà verificata dai test.

## Scelte implementative

Le tre decisioni che contano, tutte prese nella stessa direzione — preferire un
errore esplicito a un risultato plausibile ma sbagliato:

- **Due numeri nello stesso campo vengono rifiutati, non risolti.** Prendere il
  primo e buttare il secondo è una perdita invisibile. Attenzione però ai fissi
  scritti `049/8765432`: lì la barra separa il prefisso dal numero, non due
  numeri, e infatti si considerano due numeri solo se entrambi i pezzi hanno
  cifre a sufficienza.
- **Gli interni (`int. 5`, `interno 12`) si rimuovono prima di estrarre le
  cifre.** Se non lo fai, l'interno si attacca al numero e ottieni un numero
  diverso, ancora valido come forma: l'errore peggiore, perché passa i
  controlli.
- **Il prefisso `39` senza `+` né `00` è ambiguo e si tocca il meno possibile.**
  `3931234567` è un cellulare che inizia per 39, non un numero con prefisso
  internazionale; il `39` si rimuove solo quando le cifre sono troppe per essere
  un numero nazionale. È l'unica euristica della libreria ed è coperta da un
  test che ne segna il confine.

Altre proprietà: la normalizzazione è **idempotente** (un numero già in E.164
torna identico), i duplicati vengono uniti conservando il conteggio delle
occorrenze e il primo valore originale, e i numeri esteri sono rifiutati con un
motivo invece di essere normalizzati male.

## Uso come libreria

```ruby
require_relative 'lib/phone_list_normalizer'

n = PhoneListNormalizer::Normalizer.new

n.normalize('049 8765432 int. 5').e164   # => "+390498765432"
n.normalize('393 1234567').e164          # => "+393931234567"
n.normalize('+33 612345678').reason      # => :unsupported_country

report = n.call(['+39 347 123 4567', '3471234567', 'n.d.'])
report.accepted.map(&:e164)              # => ["+393471234567"]
report.accepted.first.occurrences        # => 2
report.rejected.first.raw                # => "n.d."
puts report.summary
```

## Uso da riga di comando

```
$ ruby bin/normalize examples/lista_esempio.csv --colonna 3 --out ./esito

letti:        12
accettati:    5 (3 mobile, 2 fisso)
duplicati:    2
scartati:     5
  - valore vuoto                        1
  - nessuna cifra presente              1
  - troppe poche cifre                  1
  - prefisso internazionale non gestito 1
  - piu numeri nello stesso campo       1

accettati -> ./esito/accettati.csv
scartati  -> ./esito/scartati.csv
```

`esito/scartati.csv` contiene il valore originale, il motivo e il dettaglio:

```csv
valore_originale,motivo,dettaglio
,valore vuoto,
n.d.,nessuna cifra presente,
347123,troppe poche cifre,"6 cifre, minime 9"
+33 612345678,prefisso internazionale non gestito,+3361...
340 111 2222 / 340 333 4444,piu numeri nello stesso campo,340 111 2222 | 340 333 4444
```

Il comando esce con **codice 1 se ci sono scarti**: in un cron o in uno script
di import è proprio l'import silenziosamente parziale la cosa da intercettare.

## Test

```
$ ruby test/phone_list_normalizer_test.rb
24 runs, 74 assertions, 0 failures, 0 errors, 0 skips
```

Testato su Ruby 2.6. I test sono divisi in due gruppi: i formati che devono
convergere sullo stesso numero, e gli scarti — dove si verifica che ogni
rifiuto porti con sé motivo e valore originale.

## Limiti noti

Volutamente mono-paese (Italia): gestire la numerazione mondiale richiede una
tabella di piani di numerazione, e per quello la scelta giusta è una libreria
tipo `phonelib`/libphonenumber, non duecento righe scritte a mano. Qui l'ambito
è l'ingresso di liste italiane, dove serve controllo sugli scarti più che
copertura internazionale. Non c'è distinzione fra operatori mobili, né verifica
che il prefisso di rete fissa esista davvero.
