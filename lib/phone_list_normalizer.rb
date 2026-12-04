# frozen_string_literal: true

# PhoneListNormalizer
#
# Normalizza in formato E.164 i numeri di telefono provenienti da liste
# importate (CSV/XLSX esportati da gestionali, rubriche, form web), dove lo
# stesso numero puo' arrivare scritto in dieci modi diversi.
#
# Il punto della libreria non e' la normalizzazione in se', che e' facile:
# e' che **nessun valore viene scartato in silenzio**. Ogni input che non
# diventa un numero valido finisce nel report degli scarti con il valore
# originale e il motivo, cosi' chi ha prodotto la lista puo' correggerla.
# Un import che perde numeri senza dirlo e' un bug che si scopre mesi dopo,
# quando qualcuno non riceve una comunicazione.
#
# Nessuna dipendenza esterna: solo stdlib.
module PhoneListNormalizer
  VERSION = '1.0.0'

  # Prefisso internazionale gestito. La libreria e' volutamente mono-paese:
  # i numeri esteri vengono rifiutati con un motivo esplicito invece di
  # essere normalizzati male.
  ITALY_CC = '39'

  # Lunghezze ammesse per la parte nazionale (senza prefisso internazionale).
  MOBILE_LENGTHS   = (9..10).freeze  # 3xx xxxxxxx
  LANDLINE_LENGTHS = (6..11).freeze  # 0x xxxxxxx ... 0xxx xxxxxxx

  # Interni telefonici: "int. 5", "interno 12", "ext 3".
  # Vanno rimossi PRIMA di estrarre le cifre, altrimenti si attaccano al
  # numero e lo trasformano in un altro numero plausibile ma sbagliato.
  EXTENSION = /\b(?:int(?:erno)?|ext)\b\.?\s*\d{1,5}/i.freeze

  # Separatori usati quando in un solo campo finiscono piu' numeri.
  # Lo spazio e' compreso: "3471234567 3489876543" sono due numeri, non uno
  # lungo venti cifre.
  CANDIDATE_SEPARATORS = %r{[/;,]|\s+}.freeze

  REASONS = {
    blank: 'valore vuoto',
    no_digits: 'nessuna cifra presente',
    multiple_numbers: 'piu numeri nello stesso campo',
    unsupported_country: 'prefisso internazionale non gestito',
    unknown_prefix: 'non e un numero italiano valido (non inizia per 0 o 3)',
    too_short: 'troppe poche cifre',
    too_long: 'troppe cifre'
  }.freeze

  # Esito della normalizzazione di un singolo valore.
  Result = Struct.new(:raw, :e164, :kind, :reason, :detail) do
    def ok?
      !e164.nil?
    end

    def reason_label
      REASONS[reason] || reason.to_s
    end
  end

  # Numero accettato, con quante volte e' comparso nella lista di partenza.
  Number = Struct.new(:e164, :kind, :occurrences, :first_raw)

  # Valore scartato: sempre con l'originale, per poterlo correggere.
  Rejection = Struct.new(:raw, :reason, :detail) do
    def reason_label
      REASONS[reason] || reason.to_s
    end
  end

  class Normalizer
    def initialize(country_code: ITALY_CC)
      @country_code = country_code
    end

    # Normalizza un singolo valore. Idempotente: un numero gia' in E.164
    # torna identico.
    def normalize(raw)
      cleaned = strip_noise(raw)
      return reject(raw, :blank) if cleaned.empty?

      multiple = multiple_candidates(cleaned)
      return reject(raw, :multiple_numbers, multiple.join(' | ')) if multiple.size > 1

      digits = cleaned.gsub(/\D/, '')
      return reject(raw, :no_digits) if digits.empty?

      international = international?(cleaned, digits)
      digits = digits.sub(/\A00/, '')

      national = strip_country_code(digits, international: international)
      return reject(raw, :unsupported_country, "+#{digits[0, 4]}...") if national.nil?

      classify(raw, national)
    end

    # Normalizza una lista di valori e restituisce un Report aggregato.
    def call(values)
      Report.new(values.map { |value| normalize(value) })
    end

    private

    def strip_noise(raw)
      raw.to_s.gsub(EXTENSION, ' ').strip
    end

    # Un campo con due numeri non va risolto prendendo il primo: si perde
    # l'altro senza accorgersene. Si rifiuta e lo si fa correggere a monte.
    #
    # Attenzione ai fissi scritti "049/8765432": la barra separa il prefisso
    # dal numero, non due numeri. Si considerano piu numeri solo se almeno
    # due pezzi hanno abbastanza cifre per essere un numero.
    def multiple_candidates(cleaned)
      cleaned.split(CANDIDATE_SEPARATORS)
             .map(&:strip)
             .select { |part| part.count('0-9') >= 6 }
    end

    def international?(cleaned, digits)
      cleaned.lstrip.start_with?('+') || digits.start_with?('00')
    end

    # Restituisce la parte nazionale, oppure nil se il numero e' estero.
    # Riceve le cifre senza l'eventuale "00" iniziale.
    def strip_country_code(digits, international:)
      if international
        return nil unless digits.start_with?(@country_code)

        return digits[@country_code.length..-1]
      end

      # Senza "+" ne "00" il prefisso internazionale e' ambiguo: "393" puo'
      # essere l'inizio di un cellulare (3931234567) oppure il 39 di prefisso
      # seguito da un numero. Si toglie solo quando le cifre sono troppe per
      # essere un numero nazionale.
      if digits.start_with?(@country_code) && digits.length >= 12
        digits[@country_code.length..-1]
      else
        digits
      end
    end

    def classify(raw, national)
      kind, lengths =
        case national[0]
        when '3' then [:mobile, MOBILE_LENGTHS]
        when '0' then [:landline, LANDLINE_LENGTHS]
        else return reject(raw, :unknown_prefix, national)
        end

      if national.length < lengths.first
        return reject(raw, :too_short, "#{national.length} cifre, minime #{lengths.first}")
      end
      if national.length > lengths.last
        return reject(raw, :too_long, "#{national.length} cifre, massime #{lengths.last}")
      end

      Result.new(raw, "+#{@country_code}#{national}", kind, nil, nil)
    end

    def reject(raw, reason, detail = nil)
      Result.new(raw, nil, nil, reason, detail)
    end
  end

  # Aggrega gli esiti: numeri accettati senza duplicati, scarti con motivo,
  # e un riepilogo stampabile che quadra con i totali di partenza.
  class Report
    attr_reader :accepted, :rejected, :total

    def initialize(results)
      @total = results.size
      @rejected = results.reject(&:ok?)
                         .map { |r| Rejection.new(r.raw, r.reason, r.detail) }
      @accepted = deduplicate(results.select(&:ok?))
      @duplicates = results.count(&:ok?) - @accepted.size
    end

    def duplicates_removed
      @duplicates
    end

    def mobile
      @accepted.select { |n| n.kind == :mobile }
    end

    def landline
      @accepted.select { |n| n.kind == :landline }
    end

    def rejected_by_reason
      @rejected.group_by(&:reason)
    end

    def summary
      lines = ["letti:        #{@total}",
               "accettati:    #{@accepted.size} (#{mobile.size} mobile, #{landline.size} fisso)",
               "duplicati:    #{@duplicates}",
               "scartati:     #{@rejected.size}"]
      grouped = rejected_by_reason.sort_by { |_, items| -items.size }
      width = grouped.map { |reason, _| (REASONS[reason] || reason).to_s.length }.max.to_i
      grouped.each do |reason, items|
        lines << format("  - %-#{width}s %d", REASONS[reason] || reason, items.size)
      end
      lines.join("\n")
    end

    def accepted_rows
      [%w[e164 tipo occorrenze primo_valore_originale]] +
        @accepted.map { |n| [n.e164, n.kind.to_s, n.occurrences, n.first_raw] }
    end

    def rejected_rows
      [%w[valore_originale motivo dettaglio]] +
        @rejected.map { |r| [r.raw, r.reason_label, r.detail] }
    end

    private

    def deduplicate(ok_results)
      index = {}
      ok_results.each do |r|
        if (found = index[r.e164])
          found.occurrences += 1
        else
          index[r.e164] = Number.new(r.e164, r.kind, 1, r.raw)
        end
      end
      index.values
    end
  end
end
